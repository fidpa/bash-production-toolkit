#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Secure File Utilities Library
# Version: 1.2.0
#
# Purpose:
#   Prevent Bash variable-substitution security vulnerabilities through
#   atomic file operations with secure temp file handling.
#
# Features:
#   - Atomic file writes (mktemp + chmod + mv)
#   - In-place appends (O_APPEND), copy-and-replace only where the caller
#     cannot write the target itself
#   - Race-condition prevention
#   - StateDirectory-aware (systemd integration)
#   - Path traversal protection
#   - Automatic temp file cleanup, chained onto existing EXIT traps
#
# Usage:
#   source "/path/to/secure-file-utils.sh"
#   sfu_write_file "$content" "/path/to/file" "644"
#   sfu_append_file "$content" "/path/to/file"
#   sfu_heredoc "/path/to/file" <<'EOF'
#   content here
#   EOF
#
# Dependencies:
#   - Bash 4.0+
#   - coreutils (mktemp, realpath, chmod, mv)
#
# Configuration (environment variables):
#   STATE_DIRECTORY - systemd StateDirectory (auto-set by systemd)
#   TMPDIR          - Custom temp directory (default: /tmp)
#
# Error Handling:
#   No set -e/-u/pipefail and no umask at file scope - a sourced library must
#   not change the caller's shell options or umask (this file is written to be
#   set -u clean). All functions return exit codes - caller handles errors.
#
# Changelog:
#   v1.2.0 (2026-10-03): sfu_append_file appends in place (O_APPEND) when the
#     caller can write the target, instead of copying the whole file to a temp
#     file and moving it back on every call. Write cost per call no longer
#     grows with the file size, lines appended concurrently by another writer
#     are no longer lost, and an existing file keeps its mode, owner and inode
#     (a new file is still created 600). Symlinks and targets the caller cannot
#     write keep the copy-and-replace path, including the sudo fallback.
#     sfu_setup_wd_protection chains onto an existing EXIT trap instead of
#     replacing it and no longer traps INT/TERM.
#   - FIX: sfu_append_file left its temp file behind when copying the existing
#     target failed (e.g. an unreadable file); repeated calls filled the temp
#     directory with orphaned empty files
#   - FIX: Removed file-scope umask 077 - it changed the umask of every script
#     that sourced the library (directly or via logging.sh/simple-logging.sh)
#     and of all their child processes. The temp directory is now created with
#     a umask scoped to a subshell
#   - FIX: sfu_setup_wd_protection replaced any EXIT trap set before it
#     (including logging.sh's log_performance handler), and its INT/TERM trap
#     returned without re-raising, so the script kept running after Ctrl-C or
#     SIGTERM. An untrapped signal still runs the EXIT cleanup
#   - sfu_heredoc rejects empty input with its own error message
#   - FIX: sfu_heredoc in write mode ends the file with a newline, like the
#     heredoc itself ($(cat) strips it). A heredoc write followed by
#     sfu_heredoc --append glued the two lines together, and .prom files
#     written this way lacked the final newline node_exporter requires
#   - NEW: sfu_heredoc --perms MODE (default 600; ignored with --append)
#   - FIX: sfu_heredoc called without arguments no longer aborts a set -u caller
#   v1.1.0 (2026-07-15): Removed file-scope set -uo pipefail - a sourced library
#     must not change the caller's shell options (leaked via logging.sh and
#     simple-logging.sh into every caller)
#   v1.0.0 (2026-01-01): Initial public release

# NOTE: No set -e/-u/pipefail here - a sourced library must not change the
# caller's shell options (this file is written to be set -u clean)

# ============================================================================
# INCLUDE GUARD
# ============================================================================
if [[ -n "${_SECURE_FILE_UTILS_LOADED:-}" ]]; then
    return 0
fi
readonly _SECURE_FILE_UTILS_LOADED=1

# NOTE: No file-scope umask - it would apply to the whole calling process and
# its children. mktemp creates files 600 anyway, sfu_write_file chmods
# explicitly, and directory/file creation below scopes umask 077 to a subshell.

# Global configuration - StateDirectory-aware
# Priority: STATE_DIRECTORY (systemd) > TMPDIR (user) > /tmp (fallback)
readonly SECURE_TEMP_DIR="${STATE_DIRECTORY:-${TMPDIR:-/tmp}}/bash-toolkit-secure-${USER:-$(whoami)}"

# Only set SCRIPT_NAME if not already defined
if [[ -z "${SCRIPT_NAME:-}" ]]; then
    readonly SCRIPT_NAME="${0##*/}"
fi

# PID for potential future use in temp file naming
# shellcheck disable=SC2034
readonly PID="$$"

# ============================================================================
# INTERNAL HELPERS
# ============================================================================

# Internal error helper - adds caller context to error messages
_sfu_error() {
    local msg="$1"

    # Get caller information (1 frame up from this function)
    # shellcheck disable=SC2207
    local caller_info
    caller_info=( $(caller 1) )
    local line="${caller_info[0]:-unknown}"
    local func="${caller_info[1]:-main}"
    local file="${caller_info[2]:-unknown}"

    file="${file##*/}"
    echo "ERROR [$file:$func:$line]: $msg" >&2
}

# Ensure secure temp directory exists
_sfu_init_temp() {
    if [[ -n "${STATE_DIRECTORY:-}" ]]; then
        # StateDirectory mode: systemd created parent
        if [[ ! -d "$STATE_DIRECTORY" ]]; then
            _sfu_error "StateDirectory parent not found: $STATE_DIRECTORY"
            return 1
        fi

        # umask in a subshell: the directory is never visible with loose
        # permissions, and the caller's umask stays untouched
        if [[ ! -d "$SECURE_TEMP_DIR" ]]; then
            if (umask 077 && mkdir -p "$SECURE_TEMP_DIR") 2>/dev/null; then
                chmod 700 "$SECURE_TEMP_DIR" 2>/dev/null || true
            fi
        fi
        return 0
    fi

    # Traditional /tmp mode
    if [[ ! -d "$SECURE_TEMP_DIR" ]]; then
        if (umask 077 && mkdir -p "$SECURE_TEMP_DIR") 2>/dev/null; then
            chmod 700 "$SECURE_TEMP_DIR" 2>/dev/null || true
        fi
    fi
    return 0
}

# Register a handler on EXIT without dropping a trap that is already set.
# The new handler runs first; the exit status is restored before the existing
# trap body runs, so a handler like logging.sh's 'local ret=$?; ...; exit "$ret"'
# still sees the script's real exit status. A raw 'trap ... EXIT' set AFTER
# this call replaces both.
_sfu_chain_exit_trap() {
    local handler="${1-}"
    [[ -n "$handler" ]] || return 0

    local existing="" body=""
    existing="$(trap -p EXIT 2>/dev/null)" || existing=""
    if [[ -n "$existing" ]]; then
        # trap -p output is shell-quoted for re-use: let bash unquote it
        # ($1=trap $2=-- $3=BODY $4=EXIT) instead of parsing it with sed
        eval "set -- $existing"
        body="${3-}"
    fi

    # Already registered (e.g. called twice): nothing to do
    [[ "$body" == *"$handler"* ]] && return 0

    if [[ -n "$body" ]]; then
        # shellcheck disable=SC2064 # Expand body now, $? at trap time
        trap -- "_sfu_exit_rc=\$?; ${handler}; (exit \"\$_sfu_exit_rc\"); ${body}" EXIT
    else
        trap -- "$handler" EXIT
    fi
}

# ============================================================================
# PUBLIC API
# ============================================================================

# Write content to file atomically
#
# Usage: sfu_write_file "content" "/path/to/target" ["permissions"]
# Returns: 0 on success, 1 on error
#
# The content is written exactly as given (printf '%s'), WITHOUT a trailing
# newline. Formats that require one (e.g. the Prometheus textfile collector,
# which otherwise rejects the file with "unexpected end of input stream")
# need it passed explicitly:
#   sfu_write_file "${content}"$'\n' "$target" 644
#
# Example:
#   sfu_write_file "$config_content" "/etc/app.conf" "644"
#
sfu_write_file() {
    local content="${1-}"
    local target="${2-}"
    local perms="${3:-600}"

    [[ -n "$content" ]] || { _sfu_error "Content cannot be empty"; return 1; }
    [[ -n "$target" ]] || { _sfu_error "Target path cannot be empty"; return 1; }

    local target_dir
    target_dir="$(dirname "$target")"
    [[ -d "$target_dir" ]] || {
        _sfu_error "Target directory '$target_dir' does not exist"
        return 1
    }

    _sfu_init_temp
    local temp_file
    temp_file=$(mktemp "$SECURE_TEMP_DIR/${SCRIPT_NAME}.XXXXXXXXXX") || {
        _sfu_error "Failed to create temp file"
        return 1
    }

    if printf '%s' "$content" > "$temp_file"; then
        if ! chmod "$perms" "$temp_file" 2>/dev/null; then
            _sfu_error "Failed to set permissions $perms"
            rm -f "$temp_file" 2>/dev/null || true
            return 1
        fi

        if [[ -w "$target_dir" ]] || [[ -w "$target" ]]; then
            if mv "$temp_file" "$target"; then
                return 0
            else
                _sfu_error "Failed to move temp file to target"
                rm -f "$temp_file" 2>/dev/null || true
                return 1
            fi
        else
            local mv_cmd
            mv_cmd="$(command -v mv)" || {
                _sfu_error "mv command not found"
                rm -f "$temp_file" 2>/dev/null || true
                return 1
            }
            if sudo "$mv_cmd" "$temp_file" "$target"; then
                return 0
            else
                _sfu_error "Failed to move temp file (sudo required)"
                rm -f "$temp_file" 2>/dev/null || true
                return 1
            fi
        fi
    else
        _sfu_error "Failed to write content to temp file"
        rm -f "$temp_file" 2>/dev/null || true
        return 1
    fi
}

# Append content (plus a newline) to a file
#
# Usage: sfu_append_file "content" "/path/to/target"
# Returns: 0 on success, 1 on error
#
# Appends IN PLACE (O_APPEND) when the caller can write the target itself: an
# existing writable regular file, or a new file in a writable directory. The
# cost per call is constant, an existing file keeps its mode, owner and inode
# (a new file is created 600), and lines that a concurrent writer appends are
# not lost. A copy-and-replace append would rewrite the whole file on every
# call and drop lines appended between the copy and the move - atomic
# replacement is right for complete writes (sfu_write_file), not for appends.
#
# Symlinks and targets the caller cannot write take the copy-and-replace path
# instead: copy the target into a private temp file, append there, move it
# back - with plain mv when the directory is writable, otherwise with sudo mv
# (non-interactive callers need a matching sudoers rule). A symlink is replaced
# by a regular file on that path rather than followed.
#
sfu_append_file() {
    local content="${1-}"
    local target="${2-}"

    [[ -n "$content" ]] || { _sfu_error "Content cannot be empty"; return 1; }
    [[ -n "$target" ]] || { _sfu_error "Target path cannot be empty"; return 1; }

    local target_dir
    target_dir="$(dirname "$target")"
    [[ -d "$target_dir" ]] || {
        _sfu_error "Target directory '$target_dir' does not exist"
        return 1
    }

    # In-place append: writable regular file, or new file in a writable
    # directory. Never through a symlink - '>>' would follow it.
    if [[ ! -L "$target" ]] && {
        { [[ -f "$target" ]] && [[ -w "$target" ]]; } ||
        { [[ ! -e "$target" ]] && [[ -w "$target_dir" ]]; }
    }; then
        # umask applies only to a newly created file; an existing file keeps
        # its permissions
        if ( umask 077; printf '%s\n' "$content" >> "$target" ); then
            return 0
        fi
        _sfu_error "Failed to append content to target '$target'"
        return 1
    fi

    # Copy-and-replace: symlink, or target not writable by the caller
    _sfu_init_temp
    local temp_file
    temp_file=$(mktemp "$SECURE_TEMP_DIR/${SCRIPT_NAME}.XXXXXXXXXX") || {
        _sfu_error "Failed to create temp file"
        return 1
    }

    if [[ -f "$target" ]] && ! cp "$target" "$temp_file"; then
        _sfu_error "Failed to copy existing file"
        rm -f "$temp_file" 2>/dev/null || true
        return 1
    fi

    if ! printf '%s\n' "$content" >> "$temp_file"; then
        _sfu_error "Failed to append content"
        rm -f "$temp_file" 2>/dev/null || true
        return 1
    fi

    if [[ -w "$target_dir" ]]; then
        if mv "$temp_file" "$target"; then
            return 0
        fi
        _sfu_error "Failed to move temp file to target"
        rm -f "$temp_file" 2>/dev/null || true
        return 1
    fi

    # Absolute path for mv so sudo does not resolve it through the caller's PATH
    local mv_cmd
    mv_cmd="$(command -v mv)" || {
        _sfu_error "mv command not found"
        rm -f "$temp_file" 2>/dev/null || true
        return 1
    }
    if sudo "$mv_cmd" "$temp_file" "$target"; then
        return 0
    fi
    _sfu_error "Failed to move temp file (sudo required)"
    rm -f "$temp_file" 2>/dev/null || true
    return 1
}

# Append single line (reversed parameter order for convenience)
#
# Usage: sfu_append_line "/path/to/file" "content"
#
sfu_append_line() {
    local target="${1-}"
    local content="${2-}"

    [[ -n "$target" ]] || { _sfu_error "Target path cannot be empty"; return 1; }
    [[ -n "$content" ]] || { _sfu_error "Content cannot be empty"; return 1; }

    sfu_append_file "$content" "$target"
}

# Validate path safety - prevents directory traversal attacks
#
# Usage: sfu_validate_path "/path/to/check" "/allowed/base/path"
# Returns: 0 if safe, 1 if unsafe
#
sfu_validate_path() {
    local target_path="$1"
    local allowed_base="${2:-/}"

    command -v realpath >/dev/null || {
        _sfu_error "realpath command not found (install coreutils)"
        return 1
    }

    local resolved_target
    local resolved_base

    resolved_target="$(realpath -m "$target_path" 2>/dev/null)" || {
        _sfu_error "Cannot resolve target path '$target_path'"
        return 1
    }

    resolved_base="$(realpath -m "$allowed_base" 2>/dev/null)" || {
        _sfu_error "Cannot resolve base path '$allowed_base'"
        return 1
    }

    # Boundary-safe check: exact match OR subdirectory
    case "$resolved_target" in
        "$resolved_base" | "$resolved_base"/*) return 0 ;;
        *)
            _sfu_error "Path '$target_path' is outside allowed base '$allowed_base'"
            return 1
            ;;
    esac
}

# Setup working directory protection with cleanup trap
#
# Usage: sfu_setup_wd_protection (call at script start)
#
# Registers sfu_cleanup_wd_protection on EXIT and CHAINS onto an EXIT trap
# that is already set (a caller trap, logging.sh's log_performance handler)
# instead of replacing it. Sets no INT/TERM trap: a library must not swallow
# signals, and an untrapped SIGINT/SIGTERM still runs the EXIT trap, so the
# cleanup fires on signals too. A raw 'trap ... EXIT' set AFTER this call
# replaces the cleanup - add your handler before calling this function.
#
sfu_setup_wd_protection() {
    # shellcheck disable=SC2155
    ORIGINAL_PWD="$(pwd)"
    readonly ORIGINAL_PWD

    # shellcheck disable=SC2155
    SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[1]}")")" && pwd)"
    readonly SCRIPT_DIR

    _sfu_chain_exit_trap 'sfu_cleanup_wd_protection'

    export ORIGINAL_PWD SCRIPT_DIR
    return 0
}

# Cleanup working directory protection
sfu_cleanup_wd_protection() {
    if [[ -n "${ORIGINAL_PWD:-}" ]]; then
        cd "$ORIGINAL_PWD" 2>/dev/null || true
    fi

    if [[ -d "$SECURE_TEMP_DIR" ]]; then
        find "$SECURE_TEMP_DIR" -name "${SCRIPT_NAME}.*" -type f -delete 2>/dev/null || true

        # Only age-cleanup in /tmp mode (not StateDirectory)
        if [[ -z "${STATE_DIRECTORY:-}" ]]; then
            find "$SECURE_TEMP_DIR" -type f -mmin +60 -delete 2>/dev/null || true
        fi
    fi
    return 0
}

# Write heredoc content to file
#
# Usage:
#   sfu_heredoc "/path/to/file" <<'EOF'
#   content here
#   EOF
#
#   sfu_heredoc --append "/path/to/file" <<'EOF'
#   appended content
#   EOF
#
#   sfu_heredoc --perms 644 "/path/to/file" <<'EOF'
#   world-readable content
#   EOF
#
# In write mode the file ends with a newline, like the heredoc itself
# ($(cat) strips it, so it is added back); --perms sets the file mode
# (default 600) and is ignored with --append.
#
sfu_heredoc() {
    local target=""
    local mode="write"
    local perms="600"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --append) mode="append"; shift ;;
            --perms)  perms="${2-}"; shift 2 || shift ;;
            *)        target="$1"; shift; break ;;
        esac
    done

    [[ -n "$target" ]] || {
        _sfu_error "Target path cannot be empty"
        echo "Usage: sfu_heredoc [--append] [--perms MODE] <target_file> <<'MARKER'" >&2
        return 1
    }

    local content
    if ! content="$(cat)"; then
        _sfu_error "Failed to read stdin content"
        return 1
    fi

    # Reject empty input here, with a heredoc-specific message (and before
    # anything is added to the content that would get past the empty check
    # in sfu_write_file/sfu_append_file)
    [[ -n "$content" ]] || { _sfu_error "Content cannot be empty (heredoc produced no output)"; return 1; }

    case "$mode" in
        write)  sfu_write_file "${content}"$'\n' "$target" "$perms" ;;
        append) sfu_append_file "$content" "$target" ;;
        *)      _sfu_error "Invalid mode '$mode'"; return 1 ;;
    esac
}

# ============================================================================
# TEST SUITE
# ============================================================================

_sfu_test() {
    local test_dir="/tmp/secure-utils-test"
    local test_file="$test_dir/test.txt"
    local test_content="Test content with \$SHELL and \$(whoami) variables"

    echo "Testing secure file utilities..."

    mkdir -p "$test_dir"

    # Test sfu_write_file
    if sfu_write_file "$test_content" "$test_file"; then
        if [[ "$(cat "$test_file")" == "$test_content" ]]; then
            echo "✅ sfu_write_file: passed"
        else
            echo "❌ sfu_write_file: content mismatch"
            return 1
        fi
    else
        echo "❌ sfu_write_file: write error"
        return 1
    fi

    # Test sfu_append_file
    if sfu_append_file "Appended line" "$test_file"; then
        if grep -q "Appended line" "$test_file"; then
            echo "✅ sfu_append_file: passed"
        else
            echo "❌ sfu_append_file: content not appended"
            return 1
        fi
    else
        echo "❌ sfu_append_file: append error"
        return 1
    fi

    # Test in-place append keeps the existing file mode
    chmod 640 "$test_file"
    if sfu_append_file "Second line" "$test_file" && \
       [[ "$(stat -c '%a' "$test_file" 2>/dev/null)" == "640" ]]; then
        echo "✅ sfu_append_file mode preserved: passed"
    else
        echo "❌ sfu_append_file mode preserved: mode changed"
        return 1
    fi

    # Test path validation
    if sfu_validate_path "$test_file" "/tmp"; then
        echo "✅ sfu_validate_path: passed"
    else
        echo "❌ sfu_validate_path: failed"
        return 1
    fi

    # Test boundary check
    if sfu_validate_path "/tmpX/evil" "/tmp" 2>/dev/null; then
        echo "❌ sfu_validate_path boundary: security bug (/tmpX matched /tmp)"
        return 1
    else
        echo "✅ sfu_validate_path boundary: passed"
    fi

    # Test heredoc
    local heredoc_file="$test_dir/heredoc.txt"
    if sfu_heredoc "$heredoc_file" <<'EOF'
Line with $SHELL
EOF
    then
        if grep -q '\$SHELL' "$heredoc_file"; then
            echo "✅ sfu_heredoc: passed"
        else
            echo "❌ sfu_heredoc: variable was substituted"
            return 1
        fi
    else
        echo "❌ sfu_heredoc: write failed"
        return 1
    fi

    rm -rf "$test_dir"
    echo "✅ All tests passed"
    return 0
}

# Run tests if executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    _sfu_test
fi
