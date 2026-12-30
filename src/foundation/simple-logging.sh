#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Simple Logging Library
# Version: 1.2.2
#
# Purpose:
#   Lightweight logging for hooks and automated tasks with file + terminal output.
#   Cross-platform compatible (Linux, macOS).
#
# Features:
#   - Hybrid logging (terminal + file + syslog)
#   - 5 log levels (DEBUG, INFO, SUCCESS, WARN, ERROR)
#   - Emoji icons for visual feedback
#   - Configurable via environment variables
#   - Include guard (single-load protection)
#
# Usage:
#   source "/path/to/simple-logging.sh"
#   log_info "Processing file"
#   log_success "Task completed"
#   log_error "Connection failed"
#   log_warning "Deprecated API used"
#   log_debug "Variable X=$X"
#
# Dependencies:
#   - Bash 4.0+
#   - secure-file-utils.sh (for atomic log writes)
#   - logger (syslog, optional)
#
# Configuration (environment variables, set before sourcing):
#   SCRIPT_NAME - Script name for logging (default: basename)
#   LOG_FILE    - Log file path (default: ~/.cache/bash-toolkit/${SCRIPT_NAME}.log)
#   LOG_TAG     - Tag for logger command (default: ${SCRIPT_NAME})
#   LOG_LEVEL   - Minimum log level (default: INFO, options: DEBUG|INFO|WARN|ERROR)
#
# When to use:
#   - Hooks (background execution)
#   - Automated tasks with file logging
#   - Cross-platform scripts (Linux + macOS)
#
# For systemd services, use logging.sh instead (journald integration).
#
# Changelog:
#   v1.2.2 (2026-12-30): ShellCheck directive for LOG_DIR, no change in behavior
#   v1.2.1 (2026-12-24): In the log file every line of a multi-line message has
#     its own timestamp and level; SCRIPT_NAME stays writable for the script
#   v1.2.0 (2026-07-15): Robustness fixes (ported from server repo review)
#     - FIX: No more set -uo pipefail at file scope (a sourced library must not
#       change the caller's shell options)
#     - FIX: log_warning() was filtered at INFO level (WARNING did not map to WARN)
#     - FIX: get_log_level_value renamed to _slog_get_log_level_value (collided
#       with logging.sh's incompatible level scale when both were loaded)
#     - FIX: Log file is created with 600 permissions (previously only chmod'ed
#       if it already existed)
#     - FIX: logger calls close stdin (prevents journald hang)
#     - NEW: Warning when loaded together with logging.sh (name collision)
#   v1.1.0 (2026-04-20): Best-effort logging - no exit 1 on unwritable log file
#   v1.0.0 (2026-01-01): Initial public release

# NOTE: No set -e/-u/pipefail here - a sourced library must not change the
# caller's shell options (this file is written to be set -u clean)

# ============================================================================
# DEPENDENCIES
# ============================================================================

SIMPLE_LOGGING_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ -f "${SIMPLE_LOGGING_LIB_DIR}/secure-file-utils.sh" ]]; then
    # shellcheck source=./secure-file-utils.sh
    source "${SIMPLE_LOGGING_LIB_DIR}/secure-file-utils.sh"
else
    echo "ERROR: secure-file-utils.sh not found" >&2
    return 1 2>/dev/null || exit 1
fi

# ============================================================================
# INCLUDE GUARD
# ============================================================================

if [[ "${_SIMPLE_LOGGING_LOADED:-}" == "true" ]]; then
    return 0
fi
readonly _SIMPLE_LOGGING_LOADED="true"

# logging.sh defines log_* functions with different semantics - loading both
# in one shell silently redefines them (last one sourced wins)
if [[ "${_LOGGING_LOADED:-}" == "true" ]]; then
    echo "WARNING: simple-logging.sh loaded after logging.sh - log_* functions are being redefined" >&2
fi

# ============================================================================
# CONFIGURATION
# ============================================================================

# Script name: use existing value if set, otherwise derive from $0
if [[ -z "${SCRIPT_NAME:-}" ]]; then
    SCRIPT_NAME="$(basename "$0" .sh)"
fi

# Log tag and level
: "${LOG_TAG:=${SCRIPT_NAME}}"
: "${LOG_LEVEL:=INFO}"
readonly LOG_TAG LOG_LEVEL

# Log file with fallback
LOG_FILE_CANDIDATE="${LOG_FILE:-${HOME}/.cache/bash-toolkit/${SCRIPT_NAME}.log}"
LOG_DIR_CANDIDATE="$(dirname "${LOG_FILE_CANDIDATE}")"

if [[ ! -d "${LOG_DIR_CANDIDATE}" ]]; then
    mkdir -p "${LOG_DIR_CANDIDATE}" 2>/dev/null || {
        echo "Warning: Cannot create log directory ${LOG_DIR_CANDIDATE}" >&2
        LOG_FILE_CANDIDATE="/tmp/${SCRIPT_NAME}.log"
        LOG_DIR_CANDIDATE="/tmp"
    }
fi

readonly LOG_FILE="${LOG_FILE_CANDIDATE}"
# shellcheck disable=SC2034  # Not used here, but scripts that load the library can read it
readonly LOG_DIR="${LOG_DIR_CANDIDATE}"

# Create log file with secure permissions (owner read/write only)
if [[ ! -f "${LOG_FILE}" ]]; then
    (umask 077 && : > "${LOG_FILE}") 2>/dev/null || true
fi
chmod 600 "${LOG_FILE}" 2>/dev/null || true

# ============================================================================
# LOG LEVEL FILTERING
# ============================================================================

# Log levels: DEBUG(0) < INFO(1) < WARN(2) < ERROR(3)
# Namespaced (_slog_): logging.sh defines get_log_level_value with a different scale
_slog_get_log_level_value() {
    local level="${1-}"
    case "$level" in
        DEBUG)        echo 0 ;;
        INFO)         echo 1 ;;
        WARN|WARNING) echo 2 ;;
        ERROR)        echo 3 ;;
        *)            echo 1 ;;
    esac
}

CURRENT_LEVEL=$(_slog_get_log_level_value "$LOG_LEVEL")
readonly CURRENT_LEVEL

should_log() {
    local level="${1:-INFO}"
    local level_value
    level_value=$(_slog_get_log_level_value "$level") || return 2

    [[ $level_value -ge $CURRENT_LEVEL ]]
}

# ============================================================================
# LOGGING FUNCTIONS
# ============================================================================

# Append a message to the log file, with timestamp and level on every line:
# otherwise text after a line break could pass for an entry of its own
_slog_append() {
    local prefix newline=$'\n'
    prefix="$(date '+%Y-%m-%d %H:%M:%S') [$1] "
    local lines=$prefix${2//"$newline"/"$newline$prefix"}
    sfu_append_line "${LOG_FILE}" "$lines"
}

log_info() {
    should_log "INFO" || return 0

    local message="$*"
    [[ -z "$message" ]] && { echo "Warning: log_info called without message" >&2; return 1; }

    echo "ℹ️  ${message}"

    _slog_append "INFO" "${message}" || {
        echo "Warning: Failed to write to log file" >&2
        return 0
    }

    logger -t "${LOG_TAG}" "${message}" </dev/null 2>/dev/null || true
    return 0
}

log_success() {
    should_log "INFO" || return 0

    local message="$*"
    [[ -z "$message" ]] && { echo "Warning: log_success called without message" >&2; return 1; }

    echo "✅ ${message}"

    _slog_append "SUCCESS" "${message}" || {
        echo "Warning: Failed to write to log file" >&2
        return 0
    }

    logger -t "${LOG_TAG}" "${message}" </dev/null 2>/dev/null || true
    return 0
}

log_error() {
    should_log "ERROR" || return 0

    local message="$*"
    [[ -z "$message" ]] && { echo "Warning: log_error called without message" >&2; return 1; }

    echo "❌ ${message}" >&2

    _slog_append "ERROR" "${message}" || {
        echo "Warning: Failed to write to log file" >&2
        return 0
    }

    logger -t "${LOG_TAG}" -p user.error "${message}" </dev/null 2>/dev/null || true
    return 0
}

log_warning() {
    should_log "WARNING" || return 0

    local message="$*"
    [[ -z "$message" ]] && { echo "Warning: log_warning called without message" >&2; return 1; }

    echo "⚠️  ${message}" >&2

    _slog_append "WARNING" "${message}" || {
        echo "Warning: Failed to write to log file" >&2
        return 0
    }

    logger -t "${LOG_TAG}" -p user.warning "${message}" </dev/null 2>/dev/null || true
    return 0
}

log_debug() {
    should_log "DEBUG" || return 0

    local message="$*"
    [[ -z "$message" ]] && { echo "Warning: log_debug called without message" >&2; return 1; }

    echo "🔍 [DEBUG] ${message}"

    _slog_append "DEBUG" "${message}" || {
        echo "Warning: Failed to write to log file" >&2
        return 0
    }

    logger -t "${LOG_TAG}" "DEBUG: ${message}" </dev/null 2>/dev/null || true
    return 0
}

# ============================================================================
# LIBRARY LOADED
# ============================================================================

if [[ "${LOG_LEVEL}" == "DEBUG" ]]; then
    log_debug "Simple Logging Library loaded (LOG_FILE=${LOG_FILE})"
fi
