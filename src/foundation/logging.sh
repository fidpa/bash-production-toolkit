#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Advanced Logging Library
# Version: 3.1.0 (Updated: 24.12.2026)
# Changelog v3.1.0 (24.12.2026): Leaves the script's functions and files alone
#   - FIX: A device or pipe as LOG_FILE (/dev/null) is written to directly instead
#     of being replaced by a file
#   - FIX: log, info, notice, warn, warning, error, debug, critical, success and
#     failure are only defined if the script has no function of that name. An
#     error() that ends the script used to be replaced by one that does not
#   - FIX: Loaded by another toolkit library, this file does nothing if the
#     script (or simple-logging.sh) already provides log_* functions
#   - FIX: rotate_log deletes only files it rotated itself, and only next to the
#     log. It also removed other files named NAME.*, in subdirectories as well
#   - FIX: JSON fields keep values with spaces ("reason=No space left" became
#     "No"). One argument is one field now
#   - FIX: A log directory that cannot be created no longer ends a set -e caller
#   - CHANGED: A log file is never written with sudo. An unwritable one used to
#     start sudo for every line
#   - FIX: A log file that cannot be written is reported once, and with
#     LOG_TO_STDOUT=false the lines go to stderr instead of being lost
#   - FIX: In the log file every line of a multi-line message has its own
#     timestamp and level, so message text cannot pass for a separate entry
#   - FIX: LOG_FORMAT=compact writes the file with LOG_TO_FILE=true
#   - FIX: LOG_FORMAT=json creates the directory of the log file, escapes all
#     control characters, and applies to log_info_structured,
#     log_notice_structured and log_error_structured
#   - FIX: LOG_ROTATE_SIZE accepts 10m, 10MB and 10MiB as well; other values are
#     reported. They turned rotation off without a log entry
#   - FIX: SCRIPT_PATH and SCRIPT_NAME stay writable for the script
# Changelog v3.0.0 (03.10.2026): Output channels reworked (ported from server repo) - BREAKING
#   - BREAKING: Console output of all log_* functions (incl. log_json, the
#     *_structured variants and LOG_FORMAT=compact) goes to stderr; stdout stays
#     free for return values ($(func), --json pipes). LOG_TO_STDOUT keeps its
#     name and now means "console output on/off" (compact honours it too)
#   - BREAKING: Journal first - when stderr is the systemd journal stream
#     ($JOURNAL_STREAM matches fd 2, detected on the first log call) every line
#     is written with an sd-daemon "<N>" priority prefix and without its own
#     timestamp, so journalctl -p warning/err works; LOG_TO_STDOUT is ignored there
#   - BREAKING: File logging is opt-in via LOG_TO_FILE=true (default false, also
#     for log_json). Exception: a terminal run with LOG_TO_STDOUT=false still
#     writes the file, so it never goes silent
#   - BREAKING: Removed LOG_TO_JOURNAL and the logger/systemd-cat backends
#     (log_to_journald_modern/_structured/_legacy). Structured KEY=VALUE fields
#     are appended to the message text, no longer sent as journald fields
#   - BREAKING: LOG_PERFORMANCE defaults to false - sourcing no longer sets an
#     EXIT trap; LOG_PERFORMANCE=true restores the metrics line at exit
#   - FIX: log_json falls back to a plain append when secure-file-utils.sh is
#     not available (the file was silently never written before)
#   - NEW: _log_is_journal() and _log_emit() - one output sink for all levels
# Changelog v2.1.0 (15.07.2026): Robustness fixes (ported from server repo review)
#   - FIX: Removed INT/TERM trap - a trap without re-raise made sourcing scripts
#     SURVIVE SIGTERM/SIGINT (systemd stop then needs SIGKILL after TimeoutStopSec)
#   - FIX: Removed ORIGINAL_PWD machinery - the library only changes directory
#     in subshells, the caller's working directory never needs restoring
#   - FIX: ERROR/CRITICAL now always logged regardless of LOG_LEVEL (matches
#     log_error_structured semantics)
#   - FIX: Exported functions work in fresh child shells (get_log_level_value and
#     log_info_structured were missing from export -f; config variables exported)
#   - FIX: Zero-arg calls (log_info $empty_var) no longer kill set -u callers
#   - FIX: No trailing space in log lines when no context fields are given
#   - FIX: log_to_journald_legacy() closes stdin (prevents journald hang)
#   - NEW: Warning when loaded together with simple-logging.sh (name collision)
# Changelog v2.0.0 (24.02.2026): 6-Level Log System (RFC 5424 aligned)
#   - NEW: LOG_LEVEL_NOTICE=2 - Between INFO and WARNING (syslog-compatible)
#   - NEW: log_notice() wrapper and notice() alias
#   - NEW: log_notice_structured() - Structured logging for NOTICE level
#   - NEW: detect_environment() - prod/dev/test auto-detection
#   - CHANGED: Level values shifted: WARNING=3, ERROR=4, CRITICAL=5 (was 2/3/4)
#   - CHANGED: log_success() now deprecated alias for log_notice()
#   - IMPROVED: journald priority mapping includes NOTICE (<5>=SD_NOTICE)
#   - IMPROVED: Metrics tracking includes notice_count
# Changelog v1.2.0 (17.01.2026): Bug fixes + log_json fields support
#   - FIX: check_log_rotation() now uses LOG_DIR instead of undefined DEFAULT_LOG_DIR
#   - FEATURE: log_json() now supports additional fields (key=value pairs)
#   - DOCS: Removed unimplemented "Prometheus metrics export" claim
#   - DOCS: Clarified log rotation is manual (not automatic)
# Changelog v1.1.0 (01.01.2026): Feature additions from server repo v2.9.0
#   - NEW: time_function() - Function performance measurement
#   - NEW: log_debug_structured(), log_warning_structured(), log_critical_structured()
#   - NEW: extract_script_version() - Auto-extract version from script headers
#   - NEW: check_log_rotation() - Manual size-based log rotation
# Changelog v1.0.1 (01.01.2026): Documentation + dependency improvements
# Changelog v1.0.0 (01.01.2026): Initial public release
#
# Purpose:
#   Enhanced logging with structured output, journal-aware output channels,
#   performance metrics, and log rotation for systemd-based Linux systems.
#
# Features:
#   - 6 log levels: DEBUG, INFO, NOTICE, WARNING, ERROR, CRITICAL (RFC 5424 aligned)
#   - Structured logging with KEY=VALUE fields
#   - Journal first: correct priorities when run as a systemd service
#   - Console output on stderr - stdout stays free for return values
#   - JSON output format
#   - Performance metrics tracking
#   - Log rotation (manual via check_log_rotation)
#   - Correlation IDs for distributed tracing
#   - Environment auto-detection (prod/dev/test)
#
# Usage:
#   source "/path/to/logging.sh"
#   log_info "Starting operation"
#   log_notice "Service started successfully"
#   log_error "Failed to connect"
#
# Dependencies:
#   - Bash 4.2+ (printf %(...)T, declare -g)
#   - Optional: secure-file-utils.sh (for atomic writes)
#   - Optional: systemd (journal priorities when stderr is the journal)
#   - Optional: uuidgen (for correlation IDs)
#
# Configuration (environment variables):
#   LOG_LEVEL        - Minimum level (default: INFO)
#   LOG_FORMAT       - Output format: standard, json, compact
#   LOG_TO_STDOUT    - Console output on stderr (default: true; ignored under systemd)
#   LOG_TO_FILE      - Also write LOG_FILE (default: false, opt-in)
#   LOG_FILE         - Log file used by LOG_TO_FILE=true (default: ${LOG_DIR}/script.log)
#   LOG_PERFORMANCE  - Log a metrics line at EXIT (default: false, sets an EXIT trap)
#   LOG_DIR          - Log directory (default: /var/log)
#   LOG_ROTATE_SIZE  - Rotation size in bytes or with K, M, G (default: 10M)
#   LOG_ROTATE_COUNT - Keep N rotated logs (default: 5)
#
# Output channels:
#   under systemd   stderr is the journal: "<N>[LEVEL] msg", priority per line
#   terminal        stderr "[HH:MM:SS] [LEVEL] msg" while LOG_TO_STDOUT=true
#   file            only with LOG_TO_FILE=true, or a terminal run with
#                   LOG_TO_STDOUT=false (otherwise that run would be silent)

# Include guard
if [[ "${_LOGGING_LOADED:-}" == "true" ]]; then
    return 0
fi

# Loaded by another toolkit library, not by the script itself: if the script
# (or simple-logging.sh) already provides log functions, leave them alone. The
# loading library then logs through them. Functions inherited from a parent
# shell that sourced this file do not count, they call log_structured.
if [[ "${_LOGGING_AS_DEPENDENCY:-}" == "true" ]]; then
    for _logging_name in log_debug log_info log_warning log_error; do
        if declare -F "$_logging_name" >/dev/null &&
            [[ "$(declare -f "$_logging_name")" != *log_structured* ]]; then
            unset _logging_name
            return 0
        fi
    done
    unset _logging_name
fi
readonly _LOGGING_LOADED="true"

# simple-logging.sh defines log_* functions with different semantics - loading
# both in one shell silently redefines them (last one sourced wins)
if [[ "${_SIMPLE_LOGGING_LOADED:-}" == "true" ]]; then
    echo "WARNING: logging.sh loaded after simple-logging.sh - log_* functions are being redefined" >&2
fi

# shellcheck disable=SC2155
_LOGGING_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly _LOGGING_LIB_DIR

# NOTE: No INT/TERM trap here - a trap without re-raise makes callers survive
# SIGTERM/SIGINT (systemd stop then needs SIGKILL after TimeoutStopSec). The
# library only changes directory in subshells, so nothing needs restoring.

# Load secure file utilities if available
if [[ -f "${_LOGGING_LIB_DIR}/secure-file-utils.sh" ]]; then
    # shellcheck source=./secure-file-utils.sh
    source "${_LOGGING_LIB_DIR}/secure-file-utils.sh"
fi

# ============================================================================
# CONFIGURATION
# ============================================================================

# LOG_TO_JOURNAL was removed in v3.0.0 - say so instead of silently ignoring it
if [[ "${LOG_TO_JOURNAL:-}" == "true" ]]; then
    echo "WARNING: logging.sh: LOG_TO_JOURNAL is no longer supported (v3.0.0) and is ignored - under systemd, stderr is the journal" >&2
fi

# Log levels (RFC 5424 aligned: 6 levels)
readonly LOG_LEVEL_DEBUG=0
readonly LOG_LEVEL_INFO=1
readonly LOG_LEVEL_NOTICE=2
readonly LOG_LEVEL_WARNING=3
readonly LOG_LEVEL_ERROR=4
readonly LOG_LEVEL_CRITICAL=5

# Defaults
: "${LOG_LEVEL:=INFO}"
: "${LOG_FORMAT:=standard}"
: "${LOG_TO_STDOUT:=true}"   # Console output on stderr (ignored under systemd)
: "${LOG_TO_FILE:=false}"    # Opt-in file logging
: "${LOG_ROTATE_SIZE:=10M}"
: "${LOG_ROTATE_COUNT:=5}"
: "${LOG_DIR:=/var/log}"

# Convert log level string to numeric
get_log_level_value() {
    local level="${1-}"
    level="${level^^}"
    case "$level" in
        DEBUG)             echo "$LOG_LEVEL_DEBUG" ;;
        INFO)              echo "$LOG_LEVEL_INFO" ;;
        NOTICE|SUCCESS)    echo "$LOG_LEVEL_NOTICE" ;;
        WARNING|WARN)      echo "$LOG_LEVEL_WARNING" ;;
        ERROR)             echo "$LOG_LEVEL_ERROR" ;;
        CRITICAL|CRIT)     echo "$LOG_LEVEL_CRITICAL" ;;
        *)                 echo "$LOG_LEVEL_INFO" ;;
    esac
}

# shellcheck disable=SC2155
CURRENT_LOG_LEVEL=$(get_log_level_value "$LOG_LEVEL")
readonly CURRENT_LOG_LEVEL

# Performance tracking
declare -gA SCRIPT_METRICS=(
    [start_time]=$(date +%s%N)
    [log_count]=0
    [error_count]=0
    [warning_count]=0
    [notice_count]=0
)

# ============================================================================
# ENVIRONMENT DETECTION
# ============================================================================

# Auto-detect execution environment: prod, dev, or test
# Uses hostname patterns and environment variables as signals
detect_environment() {
    # Explicit override takes priority
    if [[ -n "${APP_ENV:-}" ]]; then
        echo "$APP_ENV"
        return 0
    fi

    # CI/CD environments
    if [[ -n "${CI:-}" ]] || [[ -n "${GITHUB_ACTIONS:-}" ]] || [[ -n "${GITLAB_CI:-}" ]]; then
        echo "test"
        return 0
    fi

    # Hostname patterns (common conventions)
    local hostname_short
    hostname_short=$(hostname -s 2>/dev/null || echo "unknown")

    case "$hostname_short" in
        *dev*|*local*)
            echo "dev" ;;
        *test*|*staging*|*qa*)
            echo "test" ;;
        *)
            echo "prod" ;;
    esac
}

# shellcheck disable=SC2155
SCRIPT_ENV="$(detect_environment)"
readonly SCRIPT_ENV

# ============================================================================
# CORRELATION ID
# ============================================================================

if [[ -z "${CORRELATION_ID:-}" ]]; then
    if command -v uuidgen &>/dev/null; then
        # shellcheck disable=SC2155
        CORRELATION_ID="$(uuidgen)"
        readonly CORRELATION_ID
    else
        # shellcheck disable=SC2155
        CORRELATION_ID="$(date +%s%N)-$$"
        readonly CORRELATION_ID
    fi
    export CORRELATION_ID
else
    readonly CORRELATION_ID="${CORRELATION_ID}"
fi

# Auto-detect script info
if [[ -z "${SCRIPT_PATH:-}" ]]; then
    SCRIPT_PATH="${BASH_SOURCE[1]:-${0}}"
fi

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    SCRIPT_NAME="${SCRIPT_PATH##*/}"
    SCRIPT_NAME="${SCRIPT_NAME%.sh}"
fi

# ============================================================================
# JSON UTILITIES
# ============================================================================

json_escape() {
    local str="$1"
    str="${str//\\/\\\\}"
    str="${str//\"/\\\"}"
    str="${str//$'\n'/\\n}"
    str="${str//$'\r'/\\r}"
    str="${str//$'\t'/\\t}"
    str="${str//$'\b'/\\b}"
    str="${str//$'\f'/\\f}"
    # The other control characters, like the ESC of a color code
    if [[ "$str" == *[[:cntrl:]]* ]]; then
        local code char escaped
        for code in {1..31}; do
            printf -v char '\\%03o' "$code"
            printf -v char "$char"
            printf -v escaped '\\u%04x' "$code"
            str=${str//"$char"/"$escaped"}
        done
    fi
    printf '%s' "$str"
}

# ============================================================================
# FILE LOGGING
# ============================================================================

# Append finished lines to a log file
# Usage: _log_append LINES FILE
#
# Always returns 0: logging must not end a set -e caller. If the file cannot be
# written, a warning on stderr says so once, and lines that are not on the
# console already (LOG_TO_STDOUT=false) follow it there.
_log_append() {
    local lines="$1"
    local log_file="$2"

    local log_dir
    log_dir=$(dirname "$log_file")
    [[ -d "$log_dir" ]] || mkdir -p "$log_dir" 2>/dev/null || true

    if ! command -v sfu_append_file &>/dev/null; then
        if { printf '%s\n' "$lines" >> "$log_file"; } 2>/dev/null; then
            _LOG_UNWRITABLE=""
            return 0
        fi
    # A device or pipe (/dev/null) is written to directly: sfu_append_file
    # would put a regular file in its place
    elif [[ -c "$log_file" || -p "$log_file" ]]; then
        if printf '%s\n' "$lines" >> "$log_file"; then
            _LOG_UNWRITABLE=""
            return 0
        fi
    # sfu_append_file would use sudo in all other cases
    elif [[ -w "$log_dir" && ( ! -e "$log_file" || -f "$log_file" ) ]] ||
        [[ -f "$log_file" && -w "$log_file" && ! -L "$log_file" ]]; then
        if sfu_append_file "$lines" "$log_file" 2>/dev/null; then
            _LOG_UNWRITABLE=""
            return 0
        fi
    fi

    local prefix=""
    ! _log_is_journal || prefix="<4>"
    if [[ "${_LOG_UNWRITABLE:-}" != "$log_file" ]]; then
        _LOG_UNWRITABLE="$log_file"
        echo "${prefix}WARNING: logging.sh: cannot write to log file $log_file" >&2
    fi
    if [[ -z "$prefix" && "${LOG_TO_STDOUT:-true}" != "true" ]]; then
        printf '%s\n' "$lines" >&2
    fi
    return 0
}

log_to_file() {
    local level="$1"
    local message="$2"

    local prefix
    prefix="[$(date '+%Y-%m-%d %H:%M:%S')] [$level] "

    # A prefix on every line, as in the journal: otherwise text after a line
    # break could pass for an entry of its own
    local newline=$'\n'
    local lines=$prefix${message//"$newline"/"$newline$prefix"}
    _log_append "$lines" "${LOG_FILE:-${LOG_DIR}/script.log}"
}

# ============================================================================
# OUTPUT CHANNELS
# ============================================================================

# Is stderr the journal? systemd exports JOURNAL_STREAM=<dev>:<ino> for the
# stream it connects to stdout/stderr. Only a match with fd 2 counts: CI jobs
# and desktop terminals inherit the variable but write to a pipe or a pty.
# Detected on first use, not at source time, because callers may source the
# library with 2>/dev/null. Only a positive result is cached - a call made
# while fd 2 is redirected must not stick.
_log_is_journal() {
    [[ "${_LOG_JOURNAL:-}" == "true" ]] && return 0
    [[ -n "${JOURNAL_STREAM:-}" ]] || return 1
    [[ "$(stat -L -c '%d:%i' "/proc/${BASHPID}/fd/2" 2>/dev/null)" == "$JOURNAL_STREAM" ]] || return 1
    _LOG_JOURNAL=true
    return 0
}

# Single output sink for all log_* functions
# Usage: _log_emit LEVEL MESSAGE
# Journal: "<N>[LEVEL] line" per line (journald reads the sd-daemon prefix, a
# multi-line message would otherwise drop to priority 6 after its first line).
# No own timestamp there - the journal has one.
_log_emit() {
    local level="$1"
    local message="$2"
    local to_file="${LOG_TO_FILE:-false}"

    if _log_is_journal; then
        local prio line
        case "$level" in
            DEBUG)        prio=7 ;;
            INFO)         prio=6 ;;
            NOTICE)       prio=5 ;;
            WARNING|WARN) prio=4 ;;
            ERROR)        prio=3 ;;
            CRITICAL)     prio=2 ;;
            *)            prio=6 ;;
        esac
        while IFS= read -r line; do
            printf '<%s>[%s] %s\n' "$prio" "$level" "$line" >&2
        done <<< "$message"
    elif [[ "${LOG_TO_STDOUT:-true}" == "true" ]]; then
        printf '[%(%H:%M:%S)T] [%s] %s\n' -1 "$level" "$message" >&2
    else
        # Terminal run without console output: keep the file, else it is silent
        to_file=true
    fi

    if [[ "$to_file" == "true" ]]; then
        log_to_file "$level" "$message"
    fi
    return 0
}

# Standard format (LOG_FORMAT=standard) - kept as entry point, routes to _log_emit
log_with_fallback() {
    local level="$1"
    shift
    _log_emit "$level" "$*"
}

# ============================================================================
# JSON LOGGING
# ============================================================================

log_json() {
    local level="$1"
    shift
    local message="$1"
    shift

    local timestamp
    timestamp=$(date -Iseconds)
    local hostname
    hostname=$(hostname)

    local escaped_message
    escaped_message=$(json_escape "$message")

    # Parse additional fields (key=value pairs)
    local extra_fields=""
    while [[ $# -gt 0 ]]; do
        if [[ "$1" == *"="* ]]; then
            extra_fields="${extra_fields},\"$(json_escape "${1%%=*}")\":\"$(json_escape "${1#*=}")\""
        fi
        shift
    done

    local json_log
    json_log="{\"timestamp\":\"$timestamp\",\"level\":\"$level\",\"message\":\"$escaped_message\",\"hostname\":\"$hostname\",\"script\":\"${SCRIPT_NAME:-unknown}\",\"env\":\"${SCRIPT_ENV}\",\"pid\":$$${extra_fields}}"

    # Same channel rules as _log_emit; the journal gets one entry per JSON
    # object (json_escape keeps the object on one line)
    local to_file="${LOG_TO_FILE:-false}"
    if _log_is_journal; then
        local prio
        case "$level" in
            DEBUG) prio=7 ;; NOTICE) prio=5 ;; WARNING|WARN) prio=4 ;;
            ERROR) prio=3 ;; CRITICAL) prio=2 ;; *) prio=6 ;;
        esac
        printf '<%s>%s\n' "$prio" "${json_log//$'\n'/}" >&2
    elif [[ "${LOG_TO_STDOUT:-true}" == "true" ]]; then
        echo "$json_log" >&2
    else
        to_file=true
    fi

    if [[ "$to_file" == "true" ]]; then
        _log_append "$json_log" "${LOG_FILE:-${LOG_DIR}/script.json}"
    fi
    return 0
}

# ============================================================================
# STRUCTURED LOGGING
# ============================================================================

log_structured() {
    # Defensive ${N-}: 'log_info $var' with empty unquoted var passes zero args -
    # a bare $1 would kill set -u callers (unbound variable is fatal)
    local level="${1:-INFO}"
    local message="${2-}"
    shift $(( $# >= 2 ? 2 : $# ))

    # ERROR/CRITICAL always pass, matching log_error_structured semantics
    local level_value
    level_value=$(get_log_level_value "$level")
    if [[ $level_value -lt $CURRENT_LOG_LEVEL && $level_value -lt $LOG_LEVEL_ERROR ]]; then
        return 0
    fi

    # Metrics are skipped in fresh child shells: SCRIPT_METRICS is an
    # associative array and cannot be exported - increment would be fatal there
    if [[ "${_LOGGING_LOADED:-}" == "true" ]]; then
        ((SCRIPT_METRICS[log_count]++)) || true
        case "$level" in
            ERROR|CRITICAL) ((SCRIPT_METRICS[error_count]++)) || true ;;
            WARNING|WARN)   ((SCRIPT_METRICS[warning_count]++)) || true ;;
            NOTICE)         ((SCRIPT_METRICS[notice_count]++)) || true ;;
        esac
    fi

    local context="" field
    for field in "$@"; do
        context="${context:+$context }$field"
    done

    # ${context:+ $context} avoids a trailing space when no fields were given.
    # log_json gets the arguments themselves: a value may contain spaces
    case "$LOG_FORMAT" in
        json)   log_json "$level" "$message" "$@" ;;
        compact)
            if _log_is_journal; then
                _log_emit "$level" "$message${context:+ $context}"
            elif [[ "${LOG_TO_STDOUT:-true}" == "true" ]]; then
                printf '[%(%H:%M:%S)T] %s: %s\n' -1 "$level" "$message${context:+ $context}" >&2
                if [[ "${LOG_TO_FILE:-false}" == "true" ]]; then
                    log_to_file "$level" "$message${context:+ $context}"
                fi
            else
                # Terminal run without console output: file instead of silence
                log_to_file "$level" "$message${context:+ $context}"
            fi
            ;;
        *)      log_with_fallback "$level" "$message${context:+ $context}" ;;
    esac
}

# Structured logging: KEY=VALUE fields appended to the message text
# (query under systemd with: journalctl -u <unit> --grep 'KEY=VALUE')
_log_emit_structured() {
    local level="$1"
    local message="$2"
    shift 2

    if [[ "${LOG_FORMAT:-}" == "json" ]]; then
        log_json "$level" "$message" "$@"
    else
        _log_emit "$level" "$message [$*]"
    fi
}

log_info_structured() {
    local message="${1-}"
    shift $(( $# > 0 ? 1 : 0 ))

    if [[ $LOG_LEVEL_INFO -lt $CURRENT_LOG_LEVEL ]]; then
        return 0
    fi

    # Metrics skipped in child shells - associative arrays are not exportable
    if [[ "${_LOGGING_LOADED:-}" == "true" ]]; then
        ((SCRIPT_METRICS[log_count]++)) || true
    fi

    _log_emit_structured "INFO" "$message" "$@"
}

log_notice_structured() {
    local message="${1-}"
    shift $(( $# > 0 ? 1 : 0 ))

    if [[ $LOG_LEVEL_NOTICE -lt $CURRENT_LOG_LEVEL ]]; then
        return 0
    fi

    # Metrics skipped in child shells - associative arrays are not exportable
    if [[ "${_LOGGING_LOADED:-}" == "true" ]]; then
        ((SCRIPT_METRICS[log_count]++)) || true
        ((SCRIPT_METRICS[notice_count]++)) || true
    fi

    _log_emit_structured "NOTICE" "$message" "$@"
}

log_error_structured() {
    local message="${1-}"
    shift $(( $# > 0 ? 1 : 0 ))

    # Metrics skipped in child shells - associative arrays are not exportable
    if [[ "${_LOGGING_LOADED:-}" == "true" ]]; then
        ((SCRIPT_METRICS[log_count]++)) || true
        ((SCRIPT_METRICS[error_count]++)) || true
    fi

    _log_emit_structured "ERROR" "$message" "$@"
}

# ============================================================================
# PERFORMANCE LOGGING
# ============================================================================

log_performance() {
    local end_time
    end_time=$(date +%s%N)
    local start_time=${SCRIPT_METRICS[start_time]}
    local duration_ns=$((end_time - start_time))
    local duration_ms=$((duration_ns / 1000000))
    local duration_s=$((duration_ms / 1000))

    local perf_msg="Script completed | Duration: ${duration_s}s (${duration_ms}ms)"
    perf_msg="$perf_msg | Logs: ${SCRIPT_METRICS[log_count]}"
    perf_msg="$perf_msg | Errors: ${SCRIPT_METRICS[error_count]}"
    perf_msg="$perf_msg | Warnings: ${SCRIPT_METRICS[warning_count]}"
    perf_msg="$perf_msg | Notices: ${SCRIPT_METRICS[notice_count]}"

    # Not on the terminal: journal under systemd, otherwise the file (see _log_emit)
    local old_stdout="${LOG_TO_STDOUT:-true}"
    LOG_TO_STDOUT=false
    log_structured "INFO" "$perf_msg"
    LOG_TO_STDOUT="$old_stdout"
}

# ============================================================================
# LOG ROTATION
# ============================================================================

rotate_log() {
    local log_file="$1"
    local timestamp
    timestamp=$(date +%Y%m%d-%H%M%S)
    local rotated_file="${log_file}.${timestamp}"

    if [[ ! -w "$(dirname "$log_file")" ]]; then
        return 1
    fi

    mv "$log_file" "$rotated_file" 2>/dev/null || return 1

    if command -v gzip &>/dev/null; then
        gzip "$rotated_file" 2>/dev/null && rotated_file="${rotated_file}.gz"
    fi

    # Remove old logs: only files next to the log that carry the timestamp this
    # function appends. Within one directory, name order is age order.
    local log_dir log_base old_log count=0
    log_dir=$(dirname "$log_file")
    log_base=$(basename "$log_file")

    while IFS= read -r -d '' old_log; do
        [[ "${old_log##*/}" == "$log_base".[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]?(.gz) ]] || continue
        ((count++)) || true
        if [[ $count -gt $LOG_ROTATE_COUNT ]]; then
            rm -f "$old_log" 2>/dev/null || true
        fi
    done < <(find "$log_dir" -maxdepth 1 -type f -print0 2>/dev/null | sort -rz)
}

# ============================================================================
# CONVENIENCE FUNCTIONS
# ============================================================================

# ============================================================================
# MODULE MAP — 6 Log Levels + Structured Variants
# ============================================================================
#
# 1. PRIMARY LEVELS (RFC 5424 aligned)
#    log_debug()     DEBUG=0    Diagnostic details
#    log_info()      INFO=1     Normal operations
#    log_notice()    NOTICE=2   Significant events (service started, task complete)
#    log_warning()      WARNING=3     Warnings, degraded state
#    log_error()     ERROR=4    Errors, failed operations
#    log_critical()  CRITICAL=5 Fatal errors, immediate action required
#
# 2. STRUCTURED VARIANTS (KEY=VALUE fields appended to the message)
#    log_info_structured()
#    log_notice_structured()
#    log_error_structured()
#    log_debug_structured()
#    log_warning_structured()
#    log_critical_structured()
#
# 3. PERFORMANCE
#    log_performance()    Script duration + metric summary
#    time_function()      Single function execution time
#
# 4. ENVIRONMENT
#    detect_environment() prod/dev/test auto-detection
#
# 5. UTILITY
#    extract_script_version()  Extract version from script header
#    check_log_rotation()      Size-based log rotation trigger
#
# ============================================================================

log_debug()    { log_structured "DEBUG"    "$@"; }
log_info()     { log_structured "INFO"     "$@"; }
log_notice()   { log_structured "NOTICE"   "$@"; }
log_warning()     { log_structured "WARNING"     "$@"; }
log_error()    { log_structured "ERROR"    "$@"; }
log_critical() { log_structured "CRITICAL" "$@"; }

# Deprecated: log_success() → use log_notice() instead
# Kept in v3.0.0 (output-channel release); removal deferred to a later major release
log_success() { log_structured "NOTICE" "$@"; }

# The short names below are common in scripts: a function the caller defined
# before sourcing keeps its meaning (an error() that exits must go on exiting)
_LOGGING_SHORT_NAMES=()
for _logging_name in log info notice warn warning error debug critical success failure; do
    declare -F "$_logging_name" >/dev/null || _LOGGING_SHORT_NAMES+=("$_logging_name")
done
unset _logging_name

# Generic log function
declare -F log >/dev/null || log() {
    if [[ $# -eq 0 ]]; then
        return 0
    fi

    if [[ "$1" =~ ^(DEBUG|INFO|NOTICE|WARNING|WARN|ERROR|CRITICAL)$ ]]; then
        log_structured "$@"
    else
        log_structured "INFO" "$@"
    fi
}

# Aliases
declare -F info >/dev/null     || info()     { log_info     "$@"; }
declare -F notice >/dev/null   || notice()   { log_notice   "$@"; }
declare -F warn >/dev/null     || warn()     { log_warning  "$@"; }
declare -F warning >/dev/null  || warning()  { log_warning  "$@"; }
declare -F error >/dev/null    || error()    { log_error    "$@"; }
declare -F debug >/dev/null    || debug()    { log_debug    "$@"; }
declare -F critical >/dev/null || critical() { log_critical "$@"; }
declare -F success >/dev/null  || success()  { log_notice   "✓ $*"; }
declare -F failure >/dev/null  || failure()  { log_error    "✗ $*"; }

# ============================================================================
# INITIALIZATION
# ============================================================================

# Opt-in since v3.0.0: sourcing must not touch the caller's EXIT trap.
# With LOG_PERFORMANCE=true this replaces any EXIT trap set BEFORE sourcing; a
# caller trap set AFTER sourcing replaces it in turn (call log_performance in
# your own trap if you still want the metrics line). The exit status is kept.
_logging_exit_handler() {
    local ret=$?
    log_performance || true
    exit "$ret"
}

if [[ "${LOG_PERFORMANCE:-false}" == "true" ]]; then
    trap '_logging_exit_handler' EXIT
fi

# ============================================================================
# ADDITIONAL FUNCTIONS
# ============================================================================

# Log function execution time
time_function() {
    local func_name="$1"
    shift

    local start
    start=$(date +%s%N)
    "$func_name" "$@"
    local result=$?
    local end
    end=$(date +%s%N)

    local duration_ms
    duration_ms=$(( (end - start) / 1000000 ))
    log_structured "DEBUG" "Function execution" "function=$func_name" "duration_ms=$duration_ms" "exit_code=$result"

    return $result
}

# Structured logging variants
log_debug_structured()    { log_structured "DEBUG"    "$@"; }
log_warning_structured()     { log_structured "WARNING"     "$@"; }
log_critical_structured() { log_structured "CRITICAL" "$@"; }

# Extract script version from file header
extract_script_version() {
    local script_file="${1:-${SCRIPT_PATH}}"
    if [[ -f "$script_file" ]]; then
        grep -m1 -oP '(?i)(?:^#\s*)?version:\s*\K[\d.]+' "$script_file" 2>/dev/null || echo "unknown"
    else
        echo "unknown"
    fi
    return 0
}

# Check and rotate log file based on size
check_log_rotation() {
    local log_file="${1:-${LOG_FILE:-${LOG_DIR}/script.log}}"

    if [[ ! -f "$log_file" ]]; then
        return 0
    fi

    # Convert human-readable size to bytes
    if [[ ! "${LOG_ROTATE_SIZE^^}" =~ ^([0-9]+)(([KMG])I?)?B?$ ]]; then
        log_error "LOG_ROTATE_SIZE='$LOG_ROTATE_SIZE' is not a size like 500K, 10M or 1G: $log_file is not rotated"
        return 0
    fi
    local max_size_bytes=$(( 10#${BASH_REMATCH[1]} ))
    case "${BASH_REMATCH[3]}" in
        K) max_size_bytes=$(( max_size_bytes * 1024 )) ;;
        M) max_size_bytes=$(( max_size_bytes * 1024 * 1024 )) ;;
        G) max_size_bytes=$(( max_size_bytes * 1024 * 1024 * 1024 )) ;;
    esac

    local size
    size=$(stat -c%s "$log_file" 2>/dev/null || echo 0)

    if [[ $size -gt $max_size_bytes ]]; then
        rotate_log "$log_file"
    fi
    return 0
}

# Export functions for use in fresh child shells (bash -c, xargs bash, ...)
# Limitation: metrics are not tracked there (associative arrays cannot be
# exported) - child *scripts* should source the library themselves instead
export -f get_log_level_value log_structured log_json json_escape log_debug log_info log_notice log_warning log_error log_critical time_function check_log_rotation extract_script_version
export -f log_with_fallback log_to_file _log_append _log_is_journal _log_emit _log_emit_structured
export -f log_info_structured log_debug_structured log_notice_structured log_warning_structured log_error_structured log_critical_structured
export -f log_success
# Not the caller's own functions of these names
[[ ${#_LOGGING_SHORT_NAMES[@]} -eq 0 ]] || export -f "${_LOGGING_SHORT_NAMES[@]}"
unset _LOGGING_SHORT_NAMES
export -f detect_environment

# Export configuration/context consumed by the exported functions (export on
# readonly variables is legal - it only adds the attribute)
export CURRENT_LOG_LEVEL LOG_LEVEL_DEBUG LOG_LEVEL_INFO LOG_LEVEL_NOTICE LOG_LEVEL_WARNING LOG_LEVEL_ERROR LOG_LEVEL_CRITICAL
export LOG_FORMAT LOG_TO_STDOUT LOG_TO_FILE LOG_DIR
export CORRELATION_ID SCRIPT_ENV
