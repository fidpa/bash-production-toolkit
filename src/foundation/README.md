# Foundation Libraries

## ⚡ TL;DR

Core Bash libraries for production scripts: logging.sh (stderr/journal output, JSON, opt-in file logging with rotation), secure-file-utils.sh (atomic writes, race-condition prevention), error-handling.sh (domain-specific error recovery, no eval), simple-logging.sh (lightweight for hooks/cross-platform).

---

## Overview

Foundation libraries provide essential functionality for production-grade Bash scripts:

- **Structured Logging** - Console on stderr, journal priorities under systemd, opt-in file and JSON output
- **Atomic File Operations** - Race-condition prevention, secure temp files
- **Error Handling** - Domain-specific handlers, recovery functions, safe execution wrappers
- **Lightweight Logging** - Minimal logging for hooks and cross-platform scripts

## Libraries

### logging.sh

**Purpose**: Structured logging with journal-aware output channels

**Key Features**:
- All console output on stderr - stdout stays free for return values (`$(func)`, `--json` pipes)
- Journal first: under systemd each line carries its priority (`journalctl -p warning` works)
- JSON output for log aggregation
- Opt-in file logging (`LOG_TO_FILE=true`) with manual rotation (`check_log_rotation`)
- KEY=VALUE context fields appended to the message

**Key Functions**:
```bash
log_info "message"              # Info level logging
log_notice "message"            # Notice level (significant events)
log_warning "message"              # Warning level logging
log_error "message"             # Error level logging
log_critical "message"          # Critical level (immediate action)
log_debug "message"             # Debug level logging
```

**Documentation**: [LOGGING.md](../../docs/foundation/LOGGING.md)

---

### simple-logging.sh

**Purpose**: Lightweight logging for hooks and cross-platform scripts

**Key Features**:
- Terminal + file + optional syslog (`logger`) output
- Emoji prefixes for quick visual scanning
- Timestamped log file (`~/.cache/bash-toolkit/${SCRIPT_NAME}.log` by default)
- Suitable for Git hooks and portable scripts (Linux + macOS)

**Key Functions**:
```bash
log_info "message"              # Info level (stdout)
log_success "message"           # Success (stdout)
log_warning "message"           # Warning level (stderr)
log_error "message"             # Error level (stderr)
log_debug "message"             # Debug level (stdout, LOG_LEVEL=DEBUG)
```

**Documentation**: [LOGGING.md § simple-logging.sh](../../docs/foundation/LOGGING.md#simple-loggingsh)

---

### secure-file-utils.sh

**Purpose**: Atomic file operations with race-condition prevention

**Key Features**:
- Atomic writes via temp file + `chmod` + `mv` (default mode 600)
- In-place appends (`O_APPEND`): constant cost, concurrent lines kept, existing file keeps mode/owner
- Path validation (directory traversal prevention)
- No file-scope `umask` or shell options - sourcing leaves the caller untouched
- Temp file cleanup chained onto an existing EXIT trap

**Key Functions**:
```bash
sfu_write_file "content" "path" ["perms"]       # Atomic write (default 600)
sfu_append_file "content" "path"                # Append content + newline
sfu_append_line "path" "content"                # Same, reversed argument order
sfu_heredoc [--append] [--perms MODE] "path"    # Write stdin/heredoc (ends with newline)
sfu_validate_path "path" "allowed_base"         # Path validation
sfu_setup_wd_protection                         # Temp cleanup + cwd restore on EXIT
```

**Documentation**: [SECURE_FILE_UTILS.md](../../docs/foundation/SECURE_FILE_UTILS.md)

---

### error-handling.sh

**Purpose**: Domain-specific error handlers with automatic recovery

**Key Features**:
- Docker error handling (restart exited containers, health check, recovery suggestions)
- Network error handling (interface diagnostics, bring a down interface up)
- systemd service handling (restart failed / start inactive services)
- Generic handler with an optional recovery **function** (never an eval'd string)
- Safe execution wrappers without eval, opt-in ERR trap with stack traces

**Key Functions**:
```bash
handle_error "$rc" "message" "component" [recovery_fn]   # Generic handler
handle_docker_error "container" "message"                # Docker error recovery
handle_network_error "interface" "message"               # Interface diagnostics
handle_service_error "service" "message"                 # systemd service recovery
safe_execute_cmd "description" cmd arg1 arg2...          # Run a command (argument array)
safe_execute_fn func "description" [recovery_fn]         # Run a function
set_error_traps                                          # ERR trap + set -E
```

`safe_execute` is deprecated: it forwards a bare function name to `safe_execute_fn` and refuses command strings (return code 2).

**Documentation**: [ERROR_HANDLING.md](../../docs/foundation/ERROR_HANDLING.md)

## Usage Example

```bash
#!/usr/bin/env bash
set -uo pipefail

# Source foundation libraries
TOOLKIT="/path/to/bash-production-toolkit/src"
source "${TOOLKIT}/foundation/logging.sh"
source "${TOOLKIT}/foundation/secure-file-utils.sh"
source "${TOOLKIT}/foundation/error-handling.sh"

# Use logging (stderr; under systemd: the journal)
log_info "Application started"

# Use secure file operations
if sfu_write_file "config data" "/var/lib/myapp/config.txt" "644"; then
    log_notice "Configuration saved"
else
    error_code=$?
    handle_error "$error_code" "Failed to write config" "config"
fi

# Use error handling
if ! docker start my_container; then
    log_warning "Container failed to start, attempting recovery..."
    handle_docker_error "my_container" "start failed"
fi

# Run a command without eval
safe_execute_cmd "Reload nginx" systemctl reload nginx
```

## Requirements

- **Bash 4.2+** for logging.sh (`printf '%(...)T'`) and error-handling.sh (loads logging.sh); Bash 4.0+ for secure-file-utils.sh and simple-logging.sh
- **Standard Unix utilities** - coreutils (mkdir, chmod, mv, date, mktemp, stat, realpath)
- **Optional**: systemd - logging.sh writes journal priorities when stderr is the journal (detected via coreutils `stat` and `/proc`, Linux only; no `systemd-cat`/`logger` needed)
- **Optional**: `logger` (syslog output in simple-logging.sh)

## See Also

- [Back to src/](../README.md)
- [Monitoring Libraries](../monitoring/README.md)
- [Utility Libraries](../utilities/README.md)
- [Setup Guide](../../docs/SETUP.md)
- [Examples](../../examples/README.md)
