#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Error Handling Library
# Version: 1.1.1
#
# Purpose:
#   Domain-specific error handling with recovery suggestions for
#   network, docker, and systemd service errors.
#
# Features:
#   - Structured error codes (network, docker, filesystem, etc.)
#   - Domain-specific handlers with auto-diagnosis
#   - Recovery suggestions with actionable commands
#   - Error traps with stack traces
#   - Safe execution wrappers without eval (function name or argument array)
#
# Usage:
#   source "/path/to/error-handling.sh"
#   handle_network_error "eth0" "Interface down"
#   handle_docker_error "nginx" "Container crashed"
#   handle_service_error "myservice" "Failed to start"
#
#   # Run a command (argument array, never re-parsed by the shell):
#   safe_execute_cmd "Restart nginx" systemctl restart nginx
#   # Run a function, with an optional recovery function:
#   safe_execute_fn sync_data "Sync data" restore_snapshot
#
#   # Stack traces on unexpected errors (opt-in, the script decides):
#   trap 'error_trap $LINENO "$BASH_COMMAND"' ERR
#
# Dependencies:
#   - logging.sh (required)
#   - systemd (for service handling)
#   - docker (for container handling)
#
# Error Codes:
#   10 - Network error
#   20 - Docker error
#   30 - Filesystem error
#   40 - Permission error
#   50 - Configuration error
#   60 - Service error
#
# Changelog:
#   v1.1.1 (2026-12-24): handle_docker_error() no longer removes a container in
#     state "created": it never ran or failed to start, but is not broken.
#     A missing log_* function gets a fallback
#   v1.1.0 (2026-10-03): No eval on caller strings, include guard (ported from server repo)
#     - SECURITY (CWE-95): handle_error() no longer evals recovery_action. It must
#       name a defined function; anything else is refused with an error and the
#       original exit code is returned (BREAKING for command-string callers)
#     - NEW: safe_execute_fn() - run a named function, optional recovery function
#     - NEW: safe_execute_cmd() - run a command passed as argument array (no eval)
#     - DEPRECATED: safe_execute() no longer evaluates its command string. A bare
#       function name is forwarded to safe_execute_fn(); any other string is
#       refused with return code 2 (BREAKING for command-string callers)
#     - FIX: Include guard _ERROR_HANDLING_LOADED (documented in ARCHITECTURE.md but
#       missing): sourcing twice printed six "readonly variable" errors and reset
#       ERROR_COUNT/WARNING_COUNT to 0
#     - DOCS: set_error_traps() states that it enables errtrace (set -E) in the
#       calling shell, its caveats, and the trap-only alternative
#     - CHORE: shellcheck clean (quoted return codes, SC2034 on public constants)
#   v1.0.1 (2026-01-01): Documentation Improvements
#     - IMPROVED: Changelog format for backwards compatibility clarity
#     - ALIGNED: With server repo v2.0.0 best practices
#     - NO CODE CHANGES: Fully backwards compatible
#   v1.0.0 (2026-01-01): Initial public release

# Include guard (set below, once logging.sh is loaded)
[[ -n "${_ERROR_HANDLING_LOADED:-}" ]] && return 0

# ============================================================================
# DEPENDENCY: logging.sh
# ============================================================================

_EH_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ -f "${_EH_LIB_DIR}/logging.sh" ]]; then
    if ! declare -F log_info >/dev/null 2>&1; then
        # shellcheck source=./logging.sh
        source "${_EH_LIB_DIR}/logging.sh" || {
            echo "FATAL: Failed to source logging.sh" >&2
            return 1
        }
    fi
else
    echo "FATAL: logging.sh not found" >&2
    return 1
fi

readonly _ERROR_HANDLING_LOADED=true

# log_info alone does not mean that all of them exist: the script or another
# library may have defined only some
declare -F log_info >/dev/null    || log_info()    { echo "[INFO] $*" >&2; }
declare -F log_error >/dev/null   || log_error()   { echo "[ERROR] $*" >&2; }
declare -F log_warning >/dev/null || log_warning() { echo "[WARNING] $*" >&2; }
declare -F log_debug >/dev/null   || log_debug()   { :; }

# ============================================================================
# COMPATIBILITY ALIASES
# ============================================================================
# These aliases are maintained for backwards compatibility with calling scripts.
# The actual implementations are provided by logging.sh (log_warning, log_error).
# No additional code needed - this section documents the compatibility layer.

# ============================================================================
# ERROR CODES
# ============================================================================

declare -g -r ERROR_NETWORK=10
declare -g -r ERROR_DOCKER=20
# shellcheck disable=SC2034  # Public constant for callers
declare -g -r ERROR_FILESYSTEM=30
# shellcheck disable=SC2034  # Public constant for callers
declare -g -r ERROR_PERMISSION=40
# shellcheck disable=SC2034  # Public constant for callers
declare -g -r ERROR_CONFIG=50
declare -g -r ERROR_SERVICE=60

# ============================================================================
# GLOBAL STATE
# ============================================================================

declare -g ERROR_COUNT=0
declare -g WARNING_COUNT=0
declare -g RECOVERY_MODE=false

# ============================================================================
# GENERIC ERROR HANDLER
# ============================================================================

handle_error() {
    local exit_code="$1"
    local error_message="$2"
    local component="${3:-unknown}"
    local recovery_action="${4:-}"

    log_error "[$component] $error_message (Exit Code: $exit_code)"
    ((ERROR_COUNT++)) || true

    # Security (CWE-95): recovery_action must name a defined function. It is
    # never evaluated as a command string.
    if [[ -n "$recovery_action" ]]; then
        if [[ ! "$recovery_action" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]]; then
            log_error "Recovery action refused: '$recovery_action' is not a valid function name"
            return "$exit_code"
        fi
        if ! declare -F "$recovery_action" >/dev/null 2>&1; then
            log_error "Recovery action refused: function '$recovery_action' is not defined"
            return "$exit_code"
        fi
        log_info "Executing recovery function: $recovery_action"
        local recovery_exit_code=0
        "$recovery_action" || recovery_exit_code=$?
        if [[ $recovery_exit_code -eq 0 ]]; then
            log_info "Recovery successful"
            return 0
        else
            log_error "Recovery failed"
        fi
    fi

    return "$exit_code"
}

# ============================================================================
# DOMAIN-SPECIFIC HANDLERS
# ============================================================================

handle_network_error() {
    local interface="$1"
    local error_msg="$2"

    log_error "[NETWORK] Interface $interface: $error_msg"
    ((ERROR_COUNT++)) || true

    log_info "Running network diagnostics..."

    if ip link show "$interface" >/dev/null 2>&1; then
        local status
        status=$(ip link show "$interface" | grep -o "state [A-Z]*" | cut -d' ' -f2)
        log_info "Interface $interface status: $status"

        if [[ "$status" == "DOWN" ]]; then
            log_info "Attempting to bring up interface $interface..."
            if sudo ip link set "$interface" up; then
                log_info "Interface $interface activated successfully"
                return 0
            fi
        fi
    else
        log_error "Interface $interface does not exist"
        suggest_network_recovery "$interface"
    fi

    return "$ERROR_NETWORK"
}

handle_docker_error() {
    local container="$1"
    local error_msg="$2"

    log_error "[DOCKER] Container $container: $error_msg"
    ((ERROR_COUNT++)) || true

    if docker ps -a --format "table {{.Names}}" | grep -q "^$container$"; then
        local status
        status=$(docker inspect --format '{{.State.Status}}' "$container" 2>/dev/null)
        log_info "Container $container status: $status"

        case "$status" in
            "exited")
                log_info "Attempting to restart container $container..."
                if docker start "$container"; then
                    log_info "Container $container started successfully"
                    return 0
                fi
                ;;
            "running")
                log_info "Container is running, checking health..."
                check_container_health "$container"
                ;;
            "created")
                # Never ran, or its start failed (e.g. port in use): intact, and
                # removing it would lose its start parameters
                log_warning "Container $container was created but is not running, start it with: docker start $container"
                suggest_docker_recovery "$container"
                ;;
            "dead")
                log_info "Removing broken container..."
                docker rm "$container" 2>/dev/null
                suggest_docker_recovery "$container"
                ;;
        esac
    else
        log_error "Container $container does not exist"
        suggest_docker_recovery "$container"
    fi

    return "$ERROR_DOCKER"
}

handle_service_error() {
    local service="$1"
    local error_msg="$2"

    log_error "[SERVICE] $service: $error_msg"
    ((ERROR_COUNT++)) || true

    if systemctl is-enabled "$service" >/dev/null 2>&1; then
        local status
        status=$(systemctl is-active "$service")
        log_info "Service $service status: $status"

        case "$status" in
            "failed")
                log_info "Service failed, showing logs..."
                journalctl -u "$service" --lines=10 --no-pager

                log_info "Attempting to restart service $service..."
                if sudo systemctl restart "$service"; then
                    log_info "Service $service restarted successfully"
                    return 0
                fi
                ;;
            "inactive")
                log_info "Attempting to start service $service..."
                if sudo systemctl start "$service"; then
                    log_info "Service $service started successfully"
                    return 0
                fi
                ;;
        esac
    else
        log_error "Service $service is not configured"
        suggest_service_recovery "$service"
    fi

    return "$ERROR_SERVICE"
}

# ============================================================================
# RECOVERY SUGGESTIONS
# ============================================================================

suggest_network_recovery() {
    local interface="$1"
    cat << EOF

🔧 NETWORK RECOVERY OPTIONS for $interface:

1. Check hardware:
   - Verify cable connection
   - Test USB adapter power/data connection
   - Check LED status on adapter

2. Check driver status:
   lsmod | grep -E "(ax88179|r8152|asix)"
   dmesg | grep -i "$interface"

3. Manual activation:
   sudo ip link set $interface up
   sudo dhclient $interface

4. Restart network manager:
   sudo systemctl restart NetworkManager

EOF
}

suggest_docker_recovery() {
    local container="$1"
    cat << EOF

🔧 DOCKER RECOVERY OPTIONS for $container:

1. Check container logs:
   docker logs $container --tail=50

2. Recreate compose stack:
   docker-compose down
   docker-compose up -d

3. Update images:
   docker-compose pull
   docker-compose up -d

4. Check volumes:
   docker volume ls
   docker volume inspect <volume_name>

5. Fix network issues:
   docker network ls
   docker network prune

EOF
}

suggest_service_recovery() {
    local service="$1"
    cat << EOF

🔧 SERVICE RECOVERY OPTIONS for $service:

1. Check service status:
   systemctl status $service -l

2. View service logs:
   journalctl -u $service --since "1 hour ago"

3. Reinstall service:
   sudo systemctl disable $service
   sudo systemctl enable $service

4. Check configuration:
   sudo systemctl cat $service

5. Check dependencies:
   systemctl list-dependencies $service

EOF
}

# ============================================================================
# HEALTH CHECKS
# ============================================================================

check_container_health() {
    local container="$1"

    local health_status
    health_status=$(docker inspect --format '{{.State.Health.Status}}' "$container" 2>/dev/null)

    case "$health_status" in
        "healthy")
            log_info "Container $container is healthy"
            ;;
        "unhealthy")
            log_warning "Container $container is unhealthy"
            ((WARNING_COUNT++)) || true
            docker inspect --format '{{range .State.Health.Log}}{{.Output}}{{end}}' "$container"
            ;;
        "starting")
            log_info "Container $container is still starting..."
            ;;
        "")
            log_info "Container $container has no health checks"
            ;;
    esac
}

# ============================================================================
# ERROR TRAPS
# ============================================================================

# ERR trap handler that logs the failing command and a call stack.
# Install it yourself for top-level coverage without touching shell options:
#   trap 'error_trap $LINENO "$BASH_COMMAND"' ERR
# or call set_error_traps() to also cover function bodies (see below).
error_trap() {
    local exit_code=$?
    local line_number=$1
    local bash_command="$2"

    if [[ $exit_code -ne 0 ]]; then
        log_error "Unexpected error at line $line_number: '$bash_command' (Exit Code: $exit_code)"

        log_error "Call Stack:"
        local i=0
        while caller $i; do
            ((i++)) || true
        done | while read -r line func file; do
            log_error "  $file:$line in $func()"
        done
    fi
}

# Install error_trap as ERR trap and enable errtrace (set -E).
#
# This deliberately changes the CALLING shell: sourcing the library does not,
# calling this function does. set -E makes the ERR trap fire inside functions,
# command substitutions and subshells too. Know what that implies:
#   - Any non-zero status outside a condition triggers a trace, including
#     ((i++)) at i=0 and expected failures inside retry loops
#   - Commands tested by if/while/!/&&/|| never trigger it, with or without -E
#   - 'local x=$(cmd)' masks the failure of cmd (status of 'local' wins)
# If you only want top-level traces, install the trap without set -E (see
# error_trap above).
set_error_traps() {
    set -E
    trap 'error_trap $LINENO "$BASH_COMMAND"' ERR
}

# ============================================================================
# UTILITIES
# ============================================================================

# Run a named function with logging and optional recovery.
# Security (CWE-95): only function names are accepted, nothing is evaluated.
#
# Args:
#   $1 - Function name (must be defined)
#   $2 - Description for log output
#   $3 - Optional recovery function name (see handle_error)
#
# Returns:
#   0 on success, 2 if $1 is not a defined function, otherwise the
#   function's exit code (also when the recovery function succeeded)
safe_execute_fn() {
    local fn_name="${1:-}"
    local description="${2:-$fn_name}"
    local recovery_action="${3:-}"

    if [[ ! "$fn_name" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || ! declare -F "$fn_name" >/dev/null 2>&1; then
        log_error "safe_execute_fn: '$fn_name' is not a defined function"
        return 2
    fi

    log_info "Executing: $description"
    log_debug "Function: $fn_name"

    local command_exit_code=0
    "$fn_name" || command_exit_code=$?
    if [[ $command_exit_code -eq 0 ]]; then
        log_info "✅ $description successful"
        return 0
    else
        handle_error "$command_exit_code" "$description" "safe_execute" "$recovery_action"
        return "$command_exit_code"
    fi
}

# Run a command given as argument array with logging.
# Security (CWE-95): arguments are passed as-is and never re-parsed by the shell.
#
# Args:
#   $1   - Description for log output
#   $2.. - Command and its arguments
#
# Returns:
#   0 on success, 2 if no command was given, otherwise the command's exit code
safe_execute_cmd() {
    local description="${1:-}"
    shift || true
    local -a cmd=("$@")

    if [[ ${#cmd[@]} -eq 0 ]]; then
        log_error "safe_execute_cmd: no command given"
        return 2
    fi

    log_info "Executing: $description"
    log_debug "Command: ${cmd[*]}"

    local command_exit_code=0
    "${cmd[@]}" || command_exit_code=$?
    if [[ $command_exit_code -eq 0 ]]; then
        log_info "✅ $description successful"
        return 0
    else
        handle_error "$command_exit_code" "$description" "safe_execute"
        return "$command_exit_code"
    fi
}

# DEPRECATED since v1.1.0 - use safe_execute_fn() or safe_execute_cmd().
# Up to v1.0.1 this evaluated its first argument as a command string (CWE-95).
# It no longer does: a bare function name is forwarded to safe_execute_fn(),
# anything else is refused with return code 2 and a migration hint.
safe_execute() {
    local target="${1:-}"

    log_warning "safe_execute is deprecated, use safe_execute_fn or safe_execute_cmd"
    if [[ "$target" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] && declare -F "$target" >/dev/null 2>&1; then
        safe_execute_fn "$@"
        return
    fi

    log_error "safe_execute: command strings are no longer evaluated: '$target'"
    log_error "  migrate to: safe_execute_cmd \"description\" cmd arg1 arg2 ..."
    return 2
}

enable_recovery_mode() {
    # shellcheck disable=SC2034  # Public flag for callers
    RECOVERY_MODE=true
    log_info "Recovery mode enabled - automatic recovery will be attempted"
}

cleanup_and_exit() {
    local exit_code=${1:-0}

    if [[ $ERROR_COUNT -gt 0 ]] || [[ $WARNING_COUNT -gt 0 ]]; then
        echo
        log_info "=== ERROR HANDLING SUMMARY ==="
        log_info "Errors: $ERROR_COUNT"
        log_info "Warnings: $WARNING_COUNT"
    fi

    exit "$exit_code"
}

# ============================================================================
# SELF-TEST
# ============================================================================

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    echo "Error Handling Library v1.1.1"
    echo ""
    echo "Available functions:"
    echo "  - handle_error(exit_code, message, component, [recovery_function])"
    echo "  - handle_network_error(interface, message)"
    echo "  - handle_docker_error(container, message)"
    echo "  - handle_service_error(service, message)"
    echo "  - error_trap(line, command)   # trap 'error_trap \$LINENO \"\$BASH_COMMAND\"' ERR"
    echo "  - set_error_traps()           # ERR trap + set -E in the calling shell"
    echo "  - safe_execute_fn(function, description, [recovery_function])"
    echo "  - safe_execute_cmd(description, command, args...)"
    echo "  - safe_execute()              # deprecated"
    echo "  - cleanup_and_exit([exit_code])"
fi
